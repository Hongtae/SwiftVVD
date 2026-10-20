//
//  File: FontMetrics.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation
internal import FreeType
internal import HarfBuzz

/// Reads clipping distances and composition metrics without changing the selected face.
/// The caller must hold the face's existing state lock for the entire read.
enum FontMetricsReader {
    static func read(face: FT_Face, library: FT_Library?) -> Font.ClippingMetrics? {
        let os2 = FontTable(face: face, tag: 0x4f53_2f32)
        guard os2.contains(0, count: 78) else { return nil }
        let fvar = FontTable(face: face, tag: 0x6676_6172)
        let avar = FontTable(face: face, tag: 0x6176_6172)
        let mvar = FontTable(face: face, tag: 0x4d56_4152)

        guard let coordinates = selectedCoordinates(face: face, library: library,
                                                     fvar: fvar, avar: avar) else { return nil }
        return Font.ClippingMetrics(
            ascent: Double(os2.uint16(74)) + metricDelta(mvar, tag: 0x6863_6c61, coordinates: coordinates),
            descent: Double(os2.uint16(76)) + metricDelta(mvar, tag: 0x6863_6c64, coordinates: coordinates)
        )
    }

    static func compositionMetrics(face: FT_Face, library: FT_Library?,
                                   font: OpaquePointer) -> GlyphComposer.Metrics? {
        let os2 = FontTable(face: face, tag: 0x4f53_2f32)
        let fvar = FontTable(face: face, tag: 0x6676_6172)
        let avar = FontTable(face: face, tag: 0x6176_6172)
        let mvar = FontTable(face: face, tag: 0x4d56_4152)
        guard let coordinates = selectedCoordinates(face: face, library: library,
                                                     fvar: fvar, avar: avar) else { return nil }
        var xHeight = os2.uint16(0) >= 2 && os2.contains(86, count: 4) ? Int(os2.int16(86)) : 0
        var capHeight = os2.uint16(0) >= 2 && os2.contains(86, count: 4) ? Int(os2.int16(88)) : 0
        xHeight += Int(metricDelta(mvar, tag: 0x7868_6774, coordinates: coordinates).rounded(.toNearestOrAwayFromZero))
        capHeight += Int(metricDelta(mvar, tag: 0x6370_6874, coordinates: coordinates).rounded(.toNearestOrAwayFromZero))
        let ascender = Int(face.pointee.ascender)
        if xHeight == 0 || capHeight == 0 {
            // Keep the four-character lookup together. Once any character maps,
            // unmapped members contribute the missing glyph's bounds as well.
            let characters: [UInt32] = [0x78, 0x6f, 0x48, 0x4f]
            var mapped = false
            let glyphs = characters.map { character -> UInt32 in
                var glyph: UInt32 = 0
                if hb_font_get_nominal_glyph(font, character, &glyph) != 0 { mapped = true }
                return glyph
            }
            if mapped {
                let tops = glyphs.map { glyph -> Int in
                    var bounds = hb_glyph_extents_t()
                    guard hb_font_get_glyph_extents(font, glyph, &bounds) != 0 else { return 0 }
                    return Int(bounds.y_bearing / 64)
                }
                if xHeight == 0 { xHeight = (tops[0] + tops[1]) >> 1 }
                if capHeight == 0 { capHeight = (tops[2] + tops[3]) >> 1 }
            }
            if xHeight == 0 { xHeight = ascender * 2 / 3 }
            if capHeight == 0 { capHeight = ascender * 8 / 9 }
        }
        return .init(capHeight: CGFloat(capHeight), xHeight: CGFloat(xHeight),
                     ascender: CGFloat(ascender))
    }

    private static func selectedCoordinates(face: FT_Face, library: FT_Library?,
                                            fvar: FontTable, avar: FontTable) -> [Int16]? {
        var descriptor: UnsafeMutablePointer<FT_MM_Var>?
        let result = FT_Get_MM_Var(face, &descriptor)
        defer {
            if let descriptor { FT_Done_MM_Var(library, descriptor) }
        }
        let axisCount = result == 0 ? Int(descriptor?.pointee.num_axis ?? 0) : 0
        // Raw axes without a complete selected vector cannot produce a snapshot.
        guard fvar.isEmpty ? axisCount == 0 :
            fvar.contains(0, count: 16) && axisCount == Int(fvar.uint16(8)) else { return nil }
        var selected = [FT_Fixed](repeating: 0, count: axisCount)
        if axisCount > 0 {
            guard selected.withUnsafeMutableBufferPointer({
                FT_Get_Var_Design_Coordinates(face, FT_UInt(axisCount), $0.baseAddress)
            }) == 0 else { return nil }
        }
        return normalizedCoordinates(
            fvar: fvar, avar: avar, selected: selected.map { Int32(truncatingIfNeeded: $0) }
        )
    }

    private static func normalize(_ value: Int32, minimum: Int32, base: Int32, maximum: Int32) -> Int32 {
        guard minimum <= base, base <= maximum else { return 0 }
        let value = min(max(value, minimum), maximum)
        guard value != base else { return 0 }
        let lower = value < base
        // Differences and the quotient are words; only the division is widened.
        let difference = UInt32(bitPattern: value) &- UInt32(bitPattern: base)
        let numerator = lower ? Int64(Int32(bitPattern: difference)) : Int64(difference)
        let span = lower ? base &- minimum : maximum &- base
        let quotient = span == 0 ? 0 : Int32(truncatingIfNeeded: numerator * 65536 / Int64(span))
        return min(max(quotient, -65536), 65536)
    }

    private static func normalizedCoordinates(fvar: FontTable, avar: FontTable,
                                              selected: [Int32]) -> [Int16]? {
        guard !selected.isEmpty else { return fvar.isEmpty ? [] : nil }
        let start = Int(fvar.uint16(4))
        guard fvar.contains(0, count: 16), Int(fvar.uint16(8)) == selected.count,
              fvar.contains(start, count: selected.count, stride: 20) else { return nil }
        let hasMaps = avar.contains(0, count: 8)
        var mapOffset = 8
        var coordinates: [Int16] = []
        coordinates.reserveCapacity(selected.count)
        for axis in selected.indices {
            let offset = start + axis * 20
            var value = normalize(selected[axis], minimum: fvar.int32(offset + 4),
                                  base: fvar.int32(offset + 8), maximum: fvar.int32(offset + 12))
            if hasMaps {
                guard avar.contains(mapOffset, count: 2) else { return nil }
                let count = Int(avar.uint16(mapOffset))
                mapOffset += 2
                guard avar.contains(mapOffset, count: count, stride: 4) else { return nil }
                if value != 0, count >= 2 {
                    var x1 = Int64(avar.int16(mapOffset)) * 4
                    var y1 = Int64(avar.int16(mapOffset + 2)) * 4
                    for index in 1..<count {
                        let x2 = Int64(avar.int16(mapOffset + index * 4)) * 4
                        let y2 = Int64(avar.int16(mapOffset + index * 4 + 2)) * 4
                        if Int64(value) <= x2, x2 > x1, y2 >= y1 {
                            let mapped = y1 + (Int64(value) - x1) * (y2 - y1) / (x2 - x1)
                            value = Int32(min(max(mapped, -65536), 65536))
                            break
                        }
                        x1 = x2
                        y1 = y2
                    }
                }
                mapOffset += count * 4
            }
            coordinates.append(Int16((value + 2) >> 2))
        }
        if hasMaps, avar.uint16(0) >= 2, avar.contains(mapOffset, count: 8) {
            let indexOffset = Int(avar.uint32(mapOffset))
            let storeOffset = Int(avar.uint32(mapOffset + 4))
            guard storeOffset != 0, let store = VariationStore(avar.suffix(storeOffset)) else {
                return coordinates
            }
            let indices = indexOffset == 0 ? FontTable() : avar.suffix(indexOffset)
            if indexOffset != 0 {
                guard indices.contains(0, count: 1) else { return coordinates }
                let format = indices.uint8(0)
                if format <= 1, !indices.contains(0, count: format == 0 ? 4 : 6) { return coordinates }
            }
            // Each correction uses the complete unchanged first-pass vector.
            let before = coordinates
            for axis in coordinates.indices {
                let index = indexOffset == 0 ? UInt32(axis) : mappedIndex(indices, index: UInt32(axis))
                let delta = store.delta(outer: Int(index >> 16), inner: Int(index & 65535), coordinates: before)
                let value = Double(before[axis]) + delta.rounded(.toNearestOrAwayFromZero)
                coordinates[axis] = Int16(min(max(value, -16384), 16384))
            }
        }
        return coordinates
    }

    private static func mappedIndex(_ map: FontTable, index: UInt32) -> UInt32 {
        guard map.contains(0, count: 1) else { return index }
        let format = map.uint8(0)
        let header = format == 0 ? 4 : format == 1 ? 6 : 0
        guard header > 0, map.contains(0, count: header) else { return index }
        let count = format == 0 ? UInt32(map.uint16(2)) : map.uint32(2)
        guard count > 0 else { return index }
        let index = min(index, count - 1)
        let bits = UInt32(map.uint8(1) & 15) + 1
        let stride = Int((map.uint8(1) >> 4) & 3) + 1
        guard map.contains(header, count: Int(index) + 1, stride: stride) else { return index }
        var value: UInt32 = 0
        for byte in 0..<stride { value = (value << 8) | UInt32(map.uint8(header + Int(index) * stride + byte)) }
        return ((value >> bits) << 16) &+ (value & ((1 << bits) - 1))
    }

    private static func metricDelta(_ mvar: FontTable, tag: UInt32, coordinates: [Int16]) -> Double {
        guard mvar.contains(0, count: 12), mvar.uint16(0) == 1 else { return 0 }
        let stride = Int(mvar.uint16(6)), count = Int(mvar.uint16(8)), offset = Int(mvar.uint16(10))
        guard stride >= 8, count > 0, offset > 0,
              mvar.contains(12, count: count, stride: stride),
              let store = VariationStore(mvar.suffix(offset)) else { return 0 }
        var begin = 0, length = count
        while length > 0 {
            let middle = begin + length / 2
            let offset = 12 + middle * stride
            let candidate = mvar.uint32(offset)
            if candidate == tag {
                return store.delta(outer: Int(mvar.uint16(offset + 4)),
                                   inner: Int(mvar.uint16(offset + 6)), coordinates: coordinates)
            }
            if tag > candidate { begin = middle + 1; length -= 1 }
            length /= 2
        }
        return 0
    }
}

/// An owned table buffer with checked, relative byte access and shared suffixes.
private struct FontTable {
    private let bytes: [UInt8]
    private let start: Int
    var isEmpty: Bool { start == bytes.count }
    var count: Int { bytes.count - start }

    init() { bytes = []; start = 0 }

    init(data: any DataProtocol) { bytes = Array(data); start = 0 }

    init(face: FT_Face, tag: FT_ULong) {
        var size: FT_ULong = 0
        guard FT_Load_Sfnt_Table(face, tag, 0, nil, &size) == 0,
              size > 0, let count = Int(exactly: size) else { self.init(); return }
        var bytes = [UInt8](repeating: 0, count: count)
        var actual = size
        let result = bytes.withUnsafeMutableBufferPointer {
            FT_Load_Sfnt_Table(face, tag, 0, $0.baseAddress, &actual)
        }
        guard result == 0, actual == size else { self.init(); return }
        self.init(bytes: bytes, start: 0)
    }

    private init(bytes: [UInt8], start: Int) { self.bytes = bytes; self.start = start }

    func contains(_ offset: Int, count: Int, stride: Int = 1) -> Bool {
        let available = bytes.count - start
        return offset >= 0 && offset <= available && count >= 0 && stride >= 0 &&
            (stride == 0 || count <= (available - offset) / stride)
    }

    func suffix(_ offset: Int) -> Self {
        contains(offset, count: 0) ? Self(bytes: bytes, start: start + offset) : Self()
    }

    func uint8(_ offset: Int) -> UInt8 { contains(offset, count: 1) ? bytes[start + offset] : 0 }
    func uint16(_ offset: Int) -> UInt16 {
        guard contains(offset, count: 2) else { return 0 }
        return UInt16(bytes[start + offset]) << 8 | UInt16(bytes[start + offset + 1])
    }
    func int16(_ offset: Int) -> Int16 { Int16(bitPattern: uint16(offset)) }
    func uint32(_ offset: Int) -> UInt32 {
        guard contains(offset, count: 4) else { return 0 }
        return UInt32(uint16(offset)) << 16 | UInt32(uint16(offset + 2))
    }
    func int32(_ offset: Int) -> Int32 { Int32(bitPattern: uint32(offset)) }
}

private struct VariationStore {
    let bytes: FontTable
    let regions: FontTable
    let regionCount: Int
    let axisCount: Int
    let itemCount: Int

    init?(_ bytes: FontTable) {
        guard bytes.contains(0, count: 8),
              bytes.contains(8, count: Int(bytes.uint16(6)), stride: 4) else { return nil }
        let offset = Int(bytes.uint32(2))
        guard offset != 0 else { return nil }
        let regions = bytes.suffix(offset)
        guard regions.contains(0, count: 4) else { return nil }
        let axes = Int(regions.uint16(0)), count = Int(regions.uint16(2))
        guard regions.contains(4, count: count, stride: axes * 6) else { return nil }
        self.bytes = bytes
        self.regions = regions
        self.axisCount = axes
        self.regionCount = count
        self.itemCount = Int(bytes.uint16(6))
    }

    private func scalar(region: Int, coordinates: [Int16]) -> Double {
        var result = 1.0
        for axis in 0..<min(axisCount, coordinates.count) {
            let offset = 4 + (region * axisCount + axis) * 6
            let start = Int(regions.int16(offset)), peak = Int(regions.int16(offset + 2))
            let end = Int(regions.int16(offset + 4)), value = Int(coordinates[axis])
            if start > peak || peak > end || peak == 0 || (start < 0 && end > 0) { continue }
            if value < start || value > end { return 0 }
            if value == peak { continue }
            result *= value < peak ? Double(value - start) / Double(peak - start) :
                Double(end - value) / Double(end - peak)
        }
        return result
    }

    func delta(outer: Int, inner: Int, coordinates: [Int16]) -> Double {
        guard outer < itemCount, !(outer == 65535 && inner == 65535) else { return 0 }
        let itemOffset = Int(bytes.uint32(8 + outer * 4))
        guard itemOffset != 0 else { return 0 }
        let items = bytes.suffix(itemOffset)
        guard items.contains(0, count: 6) else { return 0 }
        let rows = Int(items.uint16(0)), words = Int(items.uint16(2)), count = Int(items.uint16(4))
        let wide = words & 0x7fff, longWords = words & 0x8000 != 0
        guard inner < rows, wide <= count, items.contains(6, count: count, stride: 2) else { return 0 }
        let stride = (count + wide) * (longWords ? 2 : 1), start = 6 + count * 2
        // Validate all rows of the selected item, not only the requested row.
        guard items.contains(start, count: rows, stride: stride) else { return 0 }
        var offset = start + inner * stride
        var sum = 0.0
        for index in 0..<count {
            let region = Int(items.uint16(6 + index * 2))
            guard region < regionCount else { return 0 }
            let value: Int32
            if longWords && index < wide {
                value = items.int32(offset); offset += 4
            } else if longWords || index < wide {
                value = Int32(items.int16(offset)); offset += 2
            } else {
                value = Int32(Int8(bitPattern: items.uint8(offset))); offset += 1
            }
            sum = sum.addingProduct(scalar(region: region, coordinates: coordinates), Double(value))
        }
        return sum
    }
}

/// Reads only source-program metrics; it neither interprets glyph charstrings
/// nor chooses a glyph's private dictionary from a CID font.
enum CFFMetricsReader {
    static func read(face: FT_Face, fontIndex: Int,
                     source: () -> (any FixedAddressStorageData)?) -> Font.CFFMetrics? {
        guard FT_Get_Font_Format(face).map({ String(cString: $0) }) == "CFF" else { return nil }
        let table = FontTable(face: face, tag: 0x4346_4620)
        if !table.isEmpty { return read(table, fontIndex: 0) }
        // An SFNT face without CFF1 can contain CFF2. Its FontDICT/variation
        // selection is a different contract from a font-wide CFF1 program.
        guard face.pointee.face_flags & FT_FACE_FLAG_SFNT == 0,
              let data = source() else { return nil }
        return read(FontTable(data: data), fontIndex: fontIndex)
    }

    private static func read(_ table: FontTable, fontIndex: Int) -> Font.CFFMetrics? {
        guard table.contains(0, count: 4), table.uint8(0) == 1,
              table.uint8(2) >= 4, (1...4).contains(table.uint8(3)) else { return nil }
        var position = Int(table.uint8(2))
        guard let names = index(table, position: &position),
              let tops = index(table, position: &position), names.count == tops.count,
              tops.indices.contains(fontIndex),
              let top = dictionary(table, range: tops[fontIndex]),
              top[0x0c1e] == nil, top[0x0c24] == nil, top[0x0c25] == nil,
              top[0x0c18] == nil, top[0x0c14] == nil else { return nil }
        let matrix = top[0x0c07] ?? [0.001, 0, 0, 0.001, 0, 0]
        guard matrix.count == 6 else { return nil }
        var horizontal = 0.0, vertical = 0.0
        if let entry = top[18] {
            guard entry.count == 2, let size = Int(exactly: entry[0]),
                  let offset = Int(exactly: entry[1]), table.contains(offset, count: size),
                  let values = dictionary(table, range: offset..<(offset + size)) else { return nil }
            if let value = values[10] {
                guard value.count == 1 else { return nil }
                horizontal = value[0]
            }
            if let value = values[11] {
                guard value.count == 1 else { return nil }
                vertical = value[0]
            }
        }
        return Font.CFFMetrics(
            fontMatrix: AffineTransform2(basis: Matrix2(matrix[0], matrix[1], matrix[2], matrix[3]),
                                        origin: Vector2(matrix[4], matrix[5])),
            standardHorizontalStem: horizontal, standardVerticalStem: vertical)
    }

    private static func index(_ table: FontTable, position: inout Int) -> [Range<Int>]? {
        guard table.contains(position, count: 2) else { return nil }
        let count = Int(table.uint16(position))
        position += 2
        if count == 0 { return [] }
        guard table.contains(position, count: 1) else { return nil }
        let width = Int(table.uint8(position))
        position += 1
        guard (1...4).contains(width), table.contains(position, count: count + 1, stride: width)
        else { return nil }
        let base = position + (count + 1) * width
        var ranges: [Range<Int>] = []
        var previous = 0
        for index in 0...count {
            var offset: UInt32 = 0
            for byte in 0..<width { offset = offset << 8 | UInt32(table.uint8(position + byte)) }
            position += width
            guard let value = Int(exactly: offset), value > 0,
                  table.contains(base, count: value - 1) else { return nil }
            if index == 0 {
                guard value == 1 else { return nil }
            } else {
                guard value >= previous else { return nil }
                ranges.append((base + previous - 1)..<(base + value - 1))
            }
            previous = value
        }
        position = base + previous - 1
        return ranges
    }

    private static func dictionary(_ table: FontTable, range: Range<Int>) -> [UInt16: [Double]]? {
        guard table.contains(range.lowerBound, count: range.count) else { return nil }
        var position = range.lowerBound
        var operands: [Double] = []
        var result: [UInt16: [Double]] = [:]
        func read(_ count: Int) -> UInt32? {
            guard count <= range.upperBound - position else { return nil }
            var value: UInt32 = 0
            for _ in 0..<count {
                value = value << 8 | UInt32(table.uint8(position))
                position += 1
            }
            return value
        }
        while position < range.upperBound {
            guard let byte = read(1) else { return nil }
            let number: Double
            switch byte {
            case 32...246: number = Double(Int(byte) - 139)
            case 247...250:
                guard let next = read(1) else { return nil }
                number = Double((byte - 247) * 256 + next + 108)
            case 251...254:
                guard let next = read(1) else { return nil }
                number = -Double((byte - 251) * 256 + next + 108)
            case 28:
                guard let value = read(2) else { return nil }
                number = Double(Int16(bitPattern: UInt16(value)))
            case 29:
                guard let value = read(4) else { return nil }
                number = Double(Int32(bitPattern: value))
            case 30:
                var text = ""
                var finished = false
                while !finished {
                    guard let value = read(1) else { return nil }
                    for nibble in [value >> 4, value & 15] {
                        switch nibble {
                        case 0...9: text.append(Character(String(nibble)))
                        case 10: text.append(".")
                        case 11: text.append("E")
                        case 12: text.append("E-")
                        case 14: text.append("-")
                        case 15: finished = true
                        default: return nil
                        }
                        if finished { break }
                    }
                }
                guard let value = Double(text), value.isFinite else { return nil }
                number = value
            case 0...21:
                var key = UInt16(byte)
                if byte == 12 {
                    guard let next = read(1) else { return nil }
                    key = 0x0c00 | UInt16(next)
                }
                result[key] = operands
                operands.removeAll(keepingCapacity: true)
                continue
            default: return nil
            }
            guard operands.count < 48 else { return nil }
            operands.append(number)
        }
        return operands.isEmpty ? result : nil
    }
}
