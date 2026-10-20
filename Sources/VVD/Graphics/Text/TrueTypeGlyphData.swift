//
//  File: TrueTypeGlyphData.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation

struct TrueTypeGlyphData: Sendable {
    let loca: OutlineData
    let glyf: OutlineData
    let glyphCount: Int
    let wideLocations: Bool

    init(head: OutlineData, maxp: OutlineData, loca: OutlineData, glyf: OutlineData) throws {
        glyphCount = try Int(maxp.u16(4))
        let format = try head.i16(50)
        guard format == 0 || format == 1 else { throw OutlineError.invalidData }
        wideLocations = format == 1
        try loca.check(0, (glyphCount + 1) * (wideLocations ? 4 : 2))
        self.loca = loca
        self.glyf = glyf
    }

    func data(at glyph: Int) throws -> OutlineData {
        guard glyph >= 0 && glyph < glyphCount else { throw OutlineError.invalidData }
        func location(_ index: Int) throws -> Int {
            try wideLocations ? Int(loca.u32(index * 4)) : Int(loca.u16(index * 2)) * 2
        }
        return try glyf.slice(location(glyph), location(glyph + 1))
    }

    struct Component {
        let flags: UInt16
        let glyph: Int
        let args: SIMD2<Int>
        let matrix: [Int64]
    }
    struct Program {
        var x: [Int] = []
        var y: [Int] = []
        var tags: [Bool] = []
        var ends: [Int] = []
        var components: [Component] = []
    }

    func program(_ glyph: Int) throws -> Program {
        let data = try data(at: glyph)
        if data.isEmpty { return Program() }
        let contours = try Int(data.i16(0))
        if contours == 0 { return Program() }
        var p = 10
        var result = Program()
        if contours < 0 {
            repeat {
                let flags = try data.u16(p)
                let child = try Int(data.u16(p + 2))
                p += 4
                let wide = flags & 1 != 0
                let xy = flags & 2 != 0
                func argument(_ at: Int) throws -> Int {
                    if wide { return try xy ? Int(data.i16(at)) : Int(data.u16(at)) }
                    return try xy ? Int(Int8(bitPattern: data.u8(at))) : Int(data.u8(at))
                }
                let args = try SIMD2(argument(p), argument(p + (wide ? 2 : 1)))
                p += wide ? 4 : 2
                var matrix: [Int64] = [65536, 0, 0, 65536]
                if flags & 8 != 0 {
                    let scale = try Int64(data.i16(p)) * 4
                    matrix = [scale, 0, 0, scale]
                    p += 2
                } else if flags & 64 != 0 {
                    matrix = try [Int64(data.i16(p)) * 4, 0, 0, Int64(data.i16(p + 2)) * 4]
                    p += 4
                } else if flags & 128 != 0 {
                    matrix = try (0..<4).map { try Int64(data.i16(p + $0 * 2)) * 4 }
                    p += 8
                }
                result.components.append(Component(flags: flags, glyph: child, args: args, matrix: matrix))
                if flags & 32 == 0 { break }
            } while true
            return result
        }
        for _ in 0..<contours {
            let end = try Int(data.u16(p))
            guard result.ends.last.map({ $0 < end }) ?? true else { throw OutlineError.invalidData }
            result.ends.append(end)
            p += 2
        }
        let n = (result.ends.last ?? -1) + 1
        let instructionSize = try Int(data.u16(p))
        p += 2
        try data.check(p, instructionSize)
        p += instructionSize
        var flags: [UInt8] = []
        while flags.count < n {
            let flag = try data.u8(p)
            p += 1
            var count = 1
            if flag & 8 != 0 {
                count += try Int(data.u8(p))
                p += 1
            }
            guard count <= n - flags.count else { throw OutlineError.invalidData }
            flags.append(contentsOf: repeatElement(flag, count: count))
        }
        result.tags = flags.map { $0 & 1 != 0 }
        func axis(short: UInt8, same: UInt8) throws -> [Int] {
            var value = 0
            return try flags.map { flag in
                if flag & short != 0 {
                    let delta = try Int(data.u8(p))
                    p += 1
                    value += flag & same != 0 ? delta : -delta
                } else if flag & same == 0 {
                    value += try Int(data.i16(p))
                    p += 2
                }
                return value
            }
        }
        result.x = try axis(short: 2, same: 16)
        result.y = try axis(short: 4, same: 32)
        return result
    }

}
