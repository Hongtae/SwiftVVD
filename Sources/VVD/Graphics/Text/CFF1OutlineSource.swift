//
//  File: CFF1OutlineSource.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation

struct CFF1OutlineSource: Sendable {
    let charstrings: [OutlineData]
    let subroutines: [OutlineData]
    let globalSubroutines: [OutlineData]

    init(data: OutlineData) throws {
        guard try data.u8(0) == 1 else { throw OutlineError.unsupportedProgram }
        var p = try Int(data.u8(2))
        guard p >= 4 else { throw OutlineError.invalidData }
        let names = try CFFOutlineData.index(data, &p, wideCount: false)
        let tops = try CFFOutlineData.index(data, &p, wideCount: false)
        _ = try CFFOutlineData.index(data, &p, wideCount: false)
        globalSubroutines = try CFFOutlineData.index(data, &p, wideCount: false)
        guard names.count == 1, tops.count == 1 else { throw OutlineError.unsupportedProgram }
        let top = try CFFOutlineData.dictionary(tops[0])
        guard top[0x0c1e] == nil, top[0x0c18] == nil,
              top[0x0c06] == nil || top[0x0c06] == [2],
              top[0x0c07] == nil || top[0x0c07] == [0.001, 0, 0, 0.001, 0, 0] else {
            throw OutlineError.unsupportedProgram
        }
        guard let offset = top[17], offset.count == 1, let start = Int(exactly: offset[0]),
              let fields = top[18], fields.count == 2,
              let size = Int(exactly: fields[0]), let privateStart = Int(exactly: fields[1]),
              start >= 0, size >= 0, privateStart >= 0,
              privateStart <= data.count, size <= data.count - privateStart else { throw OutlineError.invalidData }
        p = start
        charstrings = try CFFOutlineData.index(data, &p, wideCount: false)
        let dictionary = try CFFOutlineData.dictionary(data.slice(privateStart, privateStart + size))
        if let values = dictionary[19] {
            guard values.count == 1, let offset = Int(exactly: values[0]), offset >= 0,
                  offset <= data.count - privateStart else { throw OutlineError.invalidData }
            p = privateStart + offset
            subroutines = try CFFOutlineData.index(data, &p, wideCount: false)
        } else { subroutines = [] }
    }

    func outline(at glyph: Int) throws -> GlyphOutlineSource.Outline {
        guard charstrings.indices.contains(glyph) else { throw OutlineError.invalidData }
        var interpreter = CFFType2Interpreter(format: .cff1, subroutines: subroutines,
                                             globalSubroutines: globalSubroutines)
        try interpreter.run(charstrings[glyph])
        interpreter.close()
        return .init(elements: interpreter.elements, quadraticContours: nil)
    }
}
