//
//  File: CFF2OutlineSource.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation

struct CFF2OutlineSource: Sendable {
    struct FontDictionary: Sendable {
        let subroutines: [OutlineData]
        let variationIndex: Int
    }
    let charstrings: [OutlineData]
    let globalSubroutines: [OutlineData]
    let dictionaries: [FontDictionary]
    let selection: [Int]
    let regionIDs: [[Int]]
    let weights: [Double]

    init(data: OutlineData, coordinates: [Int16]) throws {
        guard try data.u8(0) == 2 else { throw OutlineError.unsupportedProgram }
        let header = try Int(data.u8(2))
        let length = try Int(data.u16(3))
        let top = try CFFOutlineData.dictionary(data.slice(header, header + length))
        // A nondefault matrix needs a separately defined source-space adapter.
        guard top[0x0c07] == nil else { throw OutlineError.unsupportedProgram }
        func offset(_ op: Int) throws -> Int {
            guard let values = top[op], values.count == 1, let value = Int(exactly: values[0]), value >= 0 else {
                throw OutlineError.invalidData
            }
            return value
        }
        var p = try offset(17)
        charstrings = try CFFOutlineData.index(data, &p)
        p = header + length
        globalSubroutines = try CFFOutlineData.index(data, &p)
        p = try offset(0x0c24)
        let fdArray = try CFFOutlineData.index(data, &p)
        guard !fdArray.isEmpty else { throw OutlineError.invalidData }
        dictionaries = try fdArray.map { bytes in
            let fields = try CFFOutlineData.dictionary(bytes)
            guard fields[0x0c07] == nil else { throw OutlineError.unsupportedProgram }
            guard let values = fields[18], values.count == 2,
                  let size = Int(exactly: values[0]), let start = Int(exactly: values[1]) else {
                throw OutlineError.invalidData
            }
            let privateFields = try CFFOutlineData.dictionary(data.slice(start, start + size))
            var subroutines: [OutlineData] = []
            if let values = privateFields[19] {
                guard values.count == 1, let relative = Int(exactly: values[0]), relative >= 0 else {
                    throw OutlineError.invalidData
                }
                var cursor = start + relative
                subroutines = try CFFOutlineData.index(data, &cursor)
            }
            let variation = privateFields[22] ?? [0]
            guard variation.count == 1, let index = Int(exactly: variation[0]), index >= 0 else {
                throw OutlineError.invalidData
            }
            return FontDictionary(subroutines: subroutines, variationIndex: index)
        }
        var selected: [Int] = []
        if top[0x0c25] == nil {
            guard dictionaries.count == 1 else { throw OutlineError.invalidData }
            selected = [Int](repeating: 0, count: charstrings.count)
        } else {
            p = try offset(0x0c25)
            let format = try data.u8(p)
            p += 1
            if format == 0 {
                selected = try (0..<charstrings.count).map { try Int(data.u8(p + $0)) }
            } else if format == 3 || format == 4 {
                let width = format == 3 ? 2 : 4
                let fdWidth = format == 3 ? 1 : 2
                func read(_ at: Int, _ width: Int) throws -> Int {
                    try width == 4 ? Int(data.u32(at)) : width == 2 ? Int(data.u16(at)) : Int(data.u8(at))
                }
                let count = try read(p, width)
                p += width
                guard count > 0, count <= charstrings.count else { throw OutlineError.invalidData }
                var ranges: [(Int, Int)] = []
                for _ in 0..<count {
                    ranges.append(try (read(p, width), read(p + width, fdWidth)))
                    p += width + fdWidth
                }
                let sentinel = try read(p, width)
                guard ranges[0].0 == 0, sentinel == charstrings.count else { throw OutlineError.invalidData }
                for i in ranges.indices {
                    let end = i + 1 < ranges.count ? ranges[i + 1].0 : sentinel
                    guard ranges[i].0 < end else { throw OutlineError.invalidData }
                    selected.append(contentsOf: repeatElement(ranges[i].1, count: end - ranges[i].0))
                }
            } else { throw OutlineError.unsupportedProgram }
        }
        let dictionaryCount = dictionaries.count
        guard selected.allSatisfy({ $0 >= 0 && $0 < dictionaryCount }) else { throw OutlineError.invalidData }
        selection = selected
        var ids: [[Int]] = []
        var scalars: [Double] = []
        if top[24] != nil {
            // The store's offsets are relative to its format word. Its usable
            // byte range extends to the CFF2 table boundary.
            let store = try data.slice(offset(24) + 2)
            guard try store.u16(0) == 1 else { throw OutlineError.unsupportedProgram }
            let regionOffset = try Int(store.u32(2))
            let count = try Int(store.u16(6))
            try store.check(8, count * 4)
            for i in 0..<count {
                let record = try Int(store.u32(8 + i * 4))
                let number = try Int(store.u16(record + 4))
                ids.append(try (0..<number).map { try Int(store.u16(record + 6 + $0 * 2)) })
            }
            let axes = try Int(store.u16(regionOffset))
            let regions = try Int(store.u16(regionOffset + 2))
            guard axes == coordinates.count else { throw OutlineError.invalidData }
            try store.check(regionOffset + 4, axes * regions * 6)
            for region in 0..<regions {
                var weight = 1.0
                for axis in 0..<axes {
                    let p = regionOffset + 4 + (region * axes + axis) * 6
                    let start = try Double(store.i16(p))
                    let peak = try Double(store.i16(p + 2))
                    let end = try Double(store.i16(p + 4))
                    let value = Double(coordinates[axis])
                    if start > peak || peak > end || peak == 0 || (start < 0 && end > 0) { continue }
                    if value < start || value > end {
                        weight = 0
                        break
                    }
                    if value == peak { continue }
                    weight *= value < peak ? (value - start) / (peak - start) : (end - value) / (end - peak)
                }
                scalars.append(weight)
            }
            guard ids.joined().allSatisfy({ scalars.indices.contains($0) }) else { throw OutlineError.invalidData }
        }
        regionIDs = ids
        weights = scalars
    }

    func outline(at glyph: Int) throws -> GlyphOutlineSource.Outline {
        guard charstrings.indices.contains(glyph) else { throw OutlineError.invalidData }
        let dictionary = dictionaries[selection[glyph]]
        var interpreter = CFFType2Interpreter(format: .cff2, subroutines: dictionary.subroutines,
            globalSubroutines: globalSubroutines, variationIndex: dictionary.variationIndex,
            regionIDs: regionIDs, weights: weights)
        try interpreter.run(charstrings[glyph])
        interpreter.close()
        return .init(elements: interpreter.elements, quadraticContours: nil)
    }

}
