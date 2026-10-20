//
//  File: CFFOutlineData.swift
//  Author: Hongtae Kim (tiff2766@gmail.com)
//
//  Copyright (c) 2022-2026 Hongtae Kim. All rights reserved.
//

import Foundation

enum CFFOutlineData {
    static func index(_ data: OutlineData, _ p: inout Int, wideCount: Bool = true) throws -> [OutlineData] {
        let count = try wideCount ? Int(data.u32(p)) : Int(data.u16(p))
        p += wideCount ? 4 : 2
        if count == 0 { return [] }
        let width = try Int(data.u8(p))
        p += 1
        guard (1...4).contains(width), count < data.count, count + 1 <= (data.count - p) / width else {
            throw OutlineError.invalidData
        }
        var offsets: [Int] = []
        for _ in 0...count {
            var value = 0
            for _ in 0..<width {
                value = try value << 8 | Int(data.u8(p))
                p += 1
            }
            guard offsets.last.map({ $0 <= value }) ?? (value == 1) else { throw OutlineError.invalidData }
            offsets.append(value)
        }
        let base = p
        p += offsets[count] - 1
        try data.check(base, p - base)
        return try (0..<count).map { try data.slice(base + offsets[$0] - 1, base + offsets[$0 + 1] - 1) }
    }

    static func dictionary(_ data: OutlineData) throws -> [Int: [Double]] {
        var p = 0
        var stack: [Double] = []
        var result: [Int: [Double]] = [:]
        while p < data.count {
            let byte = try Int(data.u8(p))
            p += 1
            let value: Double
            switch byte {
            case 32...246: value = Double(byte - 139)
            case 247...250:
                value = try Double((byte - 247) * 256 + Int(data.u8(p)) + 108)
                p += 1
            case 251...254:
                value = try Double(-(byte - 251) * 256 - Int(data.u8(p)) - 108)
                p += 1
            case 28:
                value = try Double(data.i16(p))
                p += 2
            case 29:
                value = try Double(data.i32(p))
                p += 4
            case 30:
                var text = ""
                var finished = false
                while !finished {
                    let byte = try data.u8(p)
                    p += 1
                    for nibble in [byte >> 4, byte & 15] {
                        if nibble == 15 {
                            finished = true
                            break
                        }
                        switch nibble {
                        case 0...9: text += String(nibble)
                        case 10: text += "."
                        case 11: text += "E"
                        case 12: text += "E-"
                        case 14: text += "-"
                        default: throw OutlineError.invalidData
                        }
                    }
                }
                guard let number = Double(text), number.isFinite else { throw OutlineError.invalidData }
                value = number
            default:
                var op = byte
                if byte == 12 {
                    op = try 0x0c00 | Int(data.u8(p))
                    p += 1
                }
                // Private-DICT blend programs require an additional interpreter.
                guard op != 23 else { throw OutlineError.unsupportedProgram }
                result[op] = stack
                stack = []
                continue
            }
            stack.append(value)
        }
        guard stack.isEmpty else { throw OutlineError.invalidData }
        return result
    }
}
